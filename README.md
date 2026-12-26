# Jev 助手 · iOS

**装在 iPhone 上的「对话副驾」：把聊天记录交给它，它读对方真正的意思、给出危险等级和 1–3 条候选回复，一键复制或填进输入框，发不发由你。**

iOS 版基于 [Jev 聊天助手](https://github.com/jev-chat/jev-chat-jarvis)（Android，MIT）二次开发，判断题目、回复提示词、知识库规则全部与其逐字一致。

---

## 与 Android 版的区别（先读这段）

Android 能用无障碍服务读屏幕上其他 App 的聊天，能用悬浮窗盖在微信上面。**iOS 两样都不允许**，这是系统设计，没有绕过的办法。所以采集和回填两块换成了 iOS 上唯一可行的路子，判断、回复、知识库三块内核原样保留：

| 能力 | Android | iOS |
|---|---|---|
| 读聊天内容 | 无障碍服务读节点树 | **分享扩展**（选中消息 → 分享 → Jev）／**剪贴板**／**截图 OCR**／**直播读屏**（ReplayKit + 本地 OCR） |
| 图文识别 | ML Kit 离线中文模型 | **Apple Vision**（同样离线，系统自带，不增包体） |
| 看到分析结果 | 盖在微信上的悬浮窗 | **App 内原生界面**（系统不允许跨 App 悬浮窗） |
| 填进输入框 | `ACTION_SET_TEXT` | **自定义键盘**（App Group 读候选，点一下直接插进输入框）／剪贴板 |
| 自动分析 | 来消息就分析 | 手动触发（iOS 不给后台读屏的钩子） |

**用起来的手感不一样**：Android 是「它一直盯着」，iOS 是「你递给它看一眼」。

免费 Apple ID 下全部功能可用，包括键盘直填（见「免费帐号的取舍」）。

---

## 快速开始

需要 **Xcode 16+**、**iOS 17+** 的 iPhone。

```bash
brew install xcodegen          # 只需一次
cd JevAssistant
xcodegen generate              # 由 project.yml 生成 .xcodeproj
open JevAssistant.xcodeproj
```

### 装到真机

**免费 Apple ID 就能装，六步。**

> 为什么不需要付费帐号：免费 Personal Team 实测**可以**签发 `com.apple.security.application-groups`（2026-12-24 真机验证），主 App 与键盘扩展靠它传候选。分享扩展与主 App 之间仍走 URL scheme，不额外依赖 entitlement，两条路都稳。详见下面「免费帐号的取舍」。

> 本机已经在 iPhone 17 Pro Max / iPhone 14 上装好并真机验证过（含键盘直填）。下面是复现步骤，也是换一台机器时要走的流程。

**1. 确认签名。** `project.yml` 里的 `DEVELOPMENT_TEAM: S3A5CC7C4C` 是本机 Apple ID 的 Team ID，已固定，命令行和 Xcode 按 ▶ 都不用再带参数。

换你自己 fork 的话要改三处：

```yaml
DEVELOPMENT_TEAM: 你的TeamID          # Xcode → Settings → Accounts → 选中账号可查
JEV_BUNDLE_PREFIX: com.你的名字.jev   # Bundle ID 全球唯一先到先得
JEV_APP_GROUP: group.com.你的名字.jev # App Group 也必须全局唯一，且与主 App／键盘一致
```

改完跑 `xcodegen generate`。

**2. 登录 Apple ID。** Xcode → Settings（⌘,）→ Accounts → `+` → Apple ID。**这一步不做的话会报 `No Account for Team`** —— 钥匙串里有开发证书不代表 Xcode 认得这个账号。

**3. 开开发者模式。** iPhone：设置 → 隐私与安全性 → 开发者模式 → 打开 → **重启手机**。

**4. 命令行装（或 Xcode 按 ▶）：**

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild build -project JevAssistant.xcodeproj -scheme JevAssistant \
  -destination 'id=<设备UDID>' -configuration Debug -allowProvisioningUpdates
xcrun devicectl device install app --device <设备UDID> \
  ~/Library/Developer/Xcode/DerivedData/JevAssistant-*/Build/Products/Debug-iphoneos/JevAssistant.app
```

设备 UDID 用 `xcrun devicectl list devices` 查。

> 第一次构建必须带 `-allowProvisioningUpdates`，否则 xcodebuild 不会去 Apple 申请描述文件，报 `No profiles for ... were found`。

**5. 信任证书（只需一次）。** iPhone：设置 → 通用 → VPN与设备管理 → 开发者App → 选你的 Apple ID → **信任**。
不做的话点图标会闪退，报 `profile has not been explicitly trusted by the user`。

**6. 开分享扩展。** 在任意 App 里点分享 → 滑到底 → 「更多」→ 打开「Jev 分析」。

**免费帐号的限制**：App **7 天后过期**，到期重新执行第 4 步即可（设置和密钥都不会丢）；最多 3 台设备；最多 10 个 App ID。

> 不想记日子就打开 App → 设置 → **签名状态**：直接读本机 `embedded.mobileprovision` 里的 `ExpirationDate`，显示到期时间、剩余天数和签名 Team；剩 3 天起橙色提醒，过期转红。模拟器 / App Store 构建没有开发描述文件，这一节会说明原因。桌面脚本 `Jev续签重装.command` 装完也会打印真实到期时间（以前按安装日 +7 天估算，不准）。

**命令行构建（模拟器）：**

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project JevAssistant.xcodeproj -scheme JevAssistant \
  -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 17' build
```

> 这台机器的 `xcode-select` 指向 CommandLineTools，所以命令行构建必须加 `DEVELOPER_DIR`。Xcode 里点 ▶ 不受影响。

### 免费帐号的取舍

| 功能 | 免费帐号 | 说明 |
|---|---|---|
| 粘贴对话 / 截图 OCR / 剪贴板 | ✅ | 主路径，完整可用 |
| 分享扩展 | ✅ | 走 URL scheme，短对话直接带在 URL 里 |
| 长对话分享 | ✅ | 超过约 6000 字符改走剪贴板（会占用你的剪贴板） |
| **键盘「填进输入框」** | ✅ | 2026-12-24 真机实测：免费 Apple ID 可以签发 App Group，键盘已启用 |

**关于 App Group 的更正**：早期版本认定免费 Personal Team 不能 provision App Groups，把键盘锁在 `Disabled/JevKeyboard/`。实测证伪——免费账号签发出来的描述文件里明确带 `com.apple.security.application-groups = group.com.fullyzhang.jevassistant`。主 App、键盘与广播扩展共用这个容器：广播扩展只写屏幕 OCR 快照（无网络、无密钥）；主 App 写候选回复，以及供键盘跑直播分析用的接口配置与知识库摘要。

启用键盘（一次性）：设置 → 通用 → 键盘 → 添加新键盘 → 选「Jev 回复」→ 点进该键盘打开「允许完全访问」。之后在聊天输入框切到它，点候选直接填入，**发送仍由你手动完成**。

### 三步配好

1. **填密钥。** 设置 → 判断接口 → 填一把 [OpenRouter](https://openrouter.ai/) 的 API Key。回复和视觉接口留空会自动沿用这一把。每张卡都有「测试连通性」，它会发一次**真实的请求**，绿了才算通。
2. **设「我的名字」。** 设置 → 分析 → 我在聊天里的名字。粘贴进来的对话里，显示成这些名字的行会被认成你说的话。**这一项填错了判断会整个反过来**——Jev 是站在「我」的角度读「对方」的话。
3. **（可选）建一条笔记。** 知识库 → 新增笔记，写点模型不可能知道的事（生日、忌口、在做的项目），打上标签。分析相关对话时它会自动带上。

---

## 四种把对话喂进去的方式

### 1. 分享（推荐）

在微信 / QQ / 短信里长按消息 → 多选 → 分享 → **Jev 分析**。

分享扩展只负责把文字取出来递给主 App（走 `jevassistant://` URL），不发任何网络请求——密钥在主 App 的钥匙串里，扩展读不到，这是故意的。

### 2. 复制

复制一段对话，切回 App，它会自动认出来。

（分享很长的对话时也会走这条路——URL 装不下就放剪贴板。）

识别有门槛：至少两行，而且得像对话（有 `昵称: 内容` 结构，或者四行以上）。复制一个链接或密码不会弹窗。可以在设置里关掉。

> iOS 第一次会弹「允许粘贴」，那是系统的机制，不是这个 App 在偷看。

### 3. 截图

设置 → 导入 → 从相册选截图。用 **Apple Vision 本机识别**，免费、离线、图片不出手机。

截图里我/对方是靠气泡左右位置猜的，**猜不准的时候会弹确认页让你选**，不会闷头分析错的对象。

### 4. 直播读屏（免复制）

App 底部「直播」→ 点系统广播按钮 → 系统面板选「Jev 直播」→ 开始广播 → 切到微信停在聊天界面几秒。

广播扩展每 2 秒取一帧，先缩成 720 宽灰度图，再用 Apple Vision 在本机识别文字、按气泡左右位置分组，把快照写进 App Group。之后在微信输入框切到「Jev 回复」键盘，顶部会出现「读屏幕分析：「…」」和最多两条「回复更早」，点一下就直接出候选、再点一下插入输入框——**全程不用长按复制，也不用切回 App**。也可以回「直播」页点「用这段对话分析」。

三条硬约束（决定实现，不是偷懒）：

- **广播扩展只有约 50MB 内存上限**：扩展里只做 OCR 和落盘，绝不发 LLM 请求；帧先降采样，全程 `autoreleasepool`。
- **主 App 在后台会被挂起**：所以键盘才是主出口，由键盘复用同一套判断/起草/排序客户端跑分析；主 App 在分析前把接口配置和知识库摘要同步到 App Group 供键盘使用。
- **按 App 白名单读屏 iOS 做不到**：系统不暴露当前前台 App。改用会话门控——只有两侧气泡同框（或与上一会话帧有共同内容）的画面才产生识别内容，其他画面只留心跳；主 App 直播页和键盘展开时也会自报状态，避免把自家 UI 识别回去形成自反馈。

键盘右上角有「读屏」开关：绿色「读屏 开」表示键盘读屏已接入且广播在跑；点一下可暂停/恢复键盘对直播快照的消费（关闭后隐藏读屏按钮、不轮询、也不再上报面板裁剪）。**它控制不了主 App 的广播**：iOS 不允许键盘扩展弹出系统广播选择器，2026-12-26 真机实测确认；系统广播的开启只能回 Jev 助手 →「直播」页，停止只能走控制中心。

首次启动广播时状态栏有系统紫色录屏胶囊，控制中心可随时停止；快照 150 秒无心跳自动失效。不开广播也能在「直播」页用示例聊天图自检 OCR 与左右分边。系统广播面板**只能真机真人点按**触发（模拟器不支持，iOS 26 起合成事件也不弹）。

---

## 界面

- **分析** — 危险等级（1–9，带颜色环）、对方真实意图、对方要什么、最佳动作、该不该给实质内容；下面 1–3 条候选回复按 Jev 排序，点一下复制。
- **知识库** — 笔记（标题/内容/标签/常驻）和联系人（姓名/别名/关系/备注）。
- **设置** — 判断 / 回复 / 视觉三路接口，加分析开关和清空按钮。

---

## 从 GitHub 越狱版移植的内核增强

参照 [CW-1024/jev-chat-for-wechat](https://github.com/CW-1024/jev-chat-for-wechat) 的功能清单，挑了这些**不越狱也能做**的部分加进来。那个项目的自动回复、悬浮窗、防撤回、后台保活需要 hook 微信，iOS 非越狱做不到，也不该做。

| 功能 | 行为 | 代价 |
|---|---|---|
| **应付消息跳过** | 整屏都是「哈哈 / 嗯 / 收到 / 纯表情」时本地判定，不发请求 | 零 |
| **同内容复用** | 同一屏 5 分钟内重复导入直接复用结果；改模型、关系、历史条数、口吻开关都会让缓存失效 | 零 |
| **高危复核** | 判断给危险等级 ≥ 5 时，让生成层独立再打一次分，取高值；结果卡片标注「高危已复核」 | 1 次额外请求，仅高危触发 |
| **备用判断线路** | 主判断失败时自动用一条 OpenAI 兼容线路重判，排序也跟着切过去；成功时不额外发请求 | 失败时才有 |
| **口吻画像** | 从你存下的历史里统计自己说的句子的长度、语气词、emoji 习惯，写进生成提示词；不足 5 条不猜 | 零（本地统计） |
| **群聊标注** | 标题含「群」或尾部人数 `(12)` 时识别为群聊，告诉两层不要把「对方」当一对一伴侣 | 零 |
| **换一批候选** | 只重写 3 条候选并重新排序，保留判断结果 | 1 次起草 + 1 次排序 |
| **候选可编辑** | 每条候选旁的铅笔可以改词，改完直接复制 | 零 |
| **备份与迁移** | 导出/导入全部设置与知识库 JSON；默认不带密钥，导入也不覆盖本机已有的 Key | 零 |

这些开关都在「设置 → 分析 / 备用判断线路 / 备份与迁移」。全部沿用原项目的隐私边界：没有自建服务器，密钥留在钥匙串，聊天内容只在分析那一刻发给你自己配的接口。

> 顺带修掉一个原有 bug：微信「多选复制」的 `昵称 14:22 内容` 格式以前被 `昵称: 内容` 格式抢先匹配，时间被当成正文、发言人认错。现在解析顺序改对了，5 个相关测试全过。

---

## 对齐官方 Jev v1.7 / iOS 键盘版的增强

参照 [jev-chat/jev-chat-jarvis](https://github.com/jev-chat/jev-chat-jarvis) v1.7 与 [jev-chat-jarvis-ios](https://github.com/jev-chat/jev-chat-jarvis-ios) 的内核能力，补了这些纯客户端增强：

| 功能 | 行为 | 代价 |
|---|---|---|
| **话术库** | 12 种内置话术（高情商 / 贴吧老哥 / 拒绝加班 / 卑微乙方 / 稳如老狗 / 已读乱回 / 鱼塘主 / 职场黑话 / 阴阳怪气 / 情绪价值 / 夸夸 / 讨好型人格）+ 自定义；2 个生效槽位，每槽独立并发起草 2 条「前稳后放」，再统一排序 | 每个启用槽位 1 次起草请求 |
| **候选条数可选** | 1 / 2 / 3 条；只要 1 条直接跳过排序请求 | 省 1 次判断调用 |
| **语言跟随** | 按对方最后一条消息的语言起草（中 / 英 / 日 / 韩），也可固定中文 | 零 |
| **判断预设扩充** | 新增博查 Jev、Vercel AI Gateway、OpenCode Zen 三个 `/v1/systemone` 兼容预设，与 OpenRouter、TypeSafe 直连并列 | 零 |
| **HTTP 总预算** | 单次请求 30 秒超时，含退避重试在内 38 秒硬顶，避免故障线路拖到一分半 | 零 |

话术叠加在「模仿我的口吻」之上：口吻画像负责像你本人，话术负责这一轮想用的语气。设置项全部进备份 JSON 和缓存指纹。

---

## 知识库怎么起作用

- **常驻笔记**每次都带上。
- **其它笔记**：标签或标题出现在会话名字或最近 6 条消息里才带上，最多 5 条。所以**笔记要打标签才容易被命中**（这条和 Android 版一样，没做语义检索）。
- **联系人**：会话名字和姓名或任一别名匹配时生效。群名尾部的人数 `(12)`、首尾空格、大小写、零宽字符都会被忽略。
- **历史记录**默认关闭。打开后每次分析带上这个人最近 N 条，**只存在这台手机上**。
- 设置里的「清空知识库与历史」删掉笔记、联系人和历史；**API 密钥不受影响**。

> 免费的 Apple ID 装完 7 天会过期，重新 Run 一次就好——设置、密钥、知识库都存在手机上，不会丢。

---

## 隐私

- API 密钥存在 **系统钥匙串**（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`），不进 UserDefaults、不进日志、不进 git。
- 聊天内容只在分析的那一刻发给你自己配置的接口，**项目没有任何自建服务器**。
- 历史默认关闭；开了也只写进 App 沙盒。
- 分享扩展**读不到密钥**——钥匙串是按 App 隔离的，扩展只负责把文字递过来。
- 广播扩展**不联网、读不到密钥**，只把本地 OCR 结果写进 App Group。
- 键盘要在直播模式下直接出候选，需要「允许完全访问」；主 App 会把接口配置和知识库摘要同步到 App Group 供它使用（仍不上传聊天日志全文，且密钥只在你自己的设备与 App Group 容器内）。

---

## 不会做的事

- **不自动发送。** 候选要么经键盘插入输入框，要么复制到剪贴板，发送都由你手动完成。
- **不碰钱。** 转账、红包、收款码一概不碰。
- **不改别的 App。** 不 hook、不注入、不读别人的数据库。

---

## 项目结构

```
JevAssistant/
├── JevAssistant/
│   ├── API/          JevQuestions（7 道题，逐字移植）· Judge/Reply/Vision 三路客户端 · HttpJson
│   ├── Core/         Prefs · Keychain · KbStore（JSON 原子写 + 备份）· ContextBuilder · AnalysisEngine
│   │                 FillerFilter · AnalysisCache · VoiceProfile · StyleLibrary · BackupService · SigningStatus
│   │                 SharedPayload · ChatBubbleLayout · LiveCapture · KeyboardRuntime · KeyboardConfigPublisher
│   ├── Capture/      ChatTextParser（四种格式）· ScreenshotOCR（Vision 框架）
│   ├── Models/       Msg · ChatSnapshot · Analysis · Note · Contact · LogEntry · ChatContext
│   └── UI/           AnalyzeView · LiveView · ResultView · SpeakerConfirmView · KnowledgeView · SettingsView · BackupViews
├── JevShare/         分享扩展
├── JevKeyboard/      自定义键盘（App Group 读候选 / 直播快照，直接插入输入框）
├── JevLive/          广播上传扩展（每 2 秒本地 OCR → 会话门控 → App Group 快照）
├── Disabled/         历史停用的 entitlement 模板与更正说明
└── JevAssistantTests/  单元测试
```

### 核心管线

```
snapshot ──▶ ContextBuilder ──┬──▶ Jev 判断（7 题一次发）    ~1s
                              └──▶ 生成模型起草 1–3 条候选   ~3s
                                   （启用话术时每槽并发一次）
                                        │
                                        ▼
                              Jev 给候选排序（1 条时跳过）
                                        │
                                        ▼
                                  Analysis ──▶ 界面显示
```

判断和起草是**并发**发的——两者都只依赖 snapshot，互不依赖，串行会让用户白等一个来回。

---

## 测试

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild test -project JevAssistant.xcodeproj -scheme JevAssistant \
  -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 17'
```

测试覆盖：

- **JevQuestionsTests** — 7 道题的结构、选项键、危险等级 10 档、每题都带 background note、state 只带最近 10 条、空 context 不发送字段。
- **ChatTextParserTests** — 四种文本格式、时间戳不会被误认成发言人、无发言人名字时**不猜**而是上报。
- **KbStoreTests** — 名字归一化（群人数/零宽字符/大小写）、历史追加的序列规则（同一屏不重复写、下滚只追加新增、上滚不写）。
- **ShareHandoffTests / PendingShareWatcherTests** — 分享扩展 → 主 App 的 URL 传递：中文和特殊字符的编码、长文本回退剪贴板、内容指纹不匹配时拒绝分析（免得悄悄分析错的东西）。
- **EnhancementTests** — 省流判定（整屏应付消息才跳过）、缓存的指纹与时效失效、口吻画像的证据门槛、群聊标题识别、备份 JSON 往返与不带密钥的模板。
- **SigningStatusTests** — 描述文件 plist 剥离、到期时间与剩余天数、临期/过期阈值、无描述文件时的降级文案。
- **DraftingEnhancementTests** — 12 种话术的护栏与槽位解析、语言检测与跟随、动态候选条数、1–6 条候选的排序键、HTTP 退避预算、新增判断预设的 URL 拼接、草稿设置进备份与缓存指纹。
- **SharedPayloadTests** — 主 App 与键盘之间的候选传递、时效与清空。
- **LiveCaptureTests** — 直播 OCR 的 UI 词/时间清洗、双侧会话门控与延续判定、模糊去重与 recent 合并、快照待回目标与前文提取、键盘配置 JSON 往返。

### 移植保真度

`JevQuestions` 的 66 条 instructions / criteria 字符串已逐字节比对过 Android 项目的 Kotlin 源码，全部一致。这些措辞是校准过的——改一个词就会改变模型的判断——所以不要「顺手优化」这些英文。

> 注：仓库里的 `tools/jev/questions.py` 是校准脚手架，个别标点与最终发布的 Kotlin 不同（例如 `care` 那条用的是 em dash 而非 hyphen）。**以 Kotlin 为准**，本项目的 Swift 也是照着 Kotlin 写的。

---

## 已知限制

- **群聊**按一对一分析，「对方」和关系设定对群聊不准。
- **截图 OCR 的分边是猜的**：气泡左右位置在部分 App 里不可靠，拿不准时会让你手选。
- **粘贴的文本要能分清谁说的**：微信导出格式（`昵称 时间 / 正文`）和 `昵称: 内容` 都认，但如果只粘了一堆没有名字的句子，App 会问你谁是「我」。
- **Jev 主训练语言是英文**，题目用英文写、聊天内容保留中文原样。建议拿自己的真实对话校准一批（见原项目的 `tools/jev/`）。
- **免费 Apple ID 签的 App 7 天过期**，重新 Run 一次即可，数据不丢。
- **长对话分享会占用剪贴板**（URL 装不下时），分享完可以先粘回别处。
- **直播读屏要真机真人点一次系统广播面板**；无法按 App 白名单限制读屏（iOS 不提供前台 App 查询），靠会话门控收口；键盘读屏分析需先打开 Jev 助手让主 App 同步一次接口配置。

---

## 版权与许可

基于 [Jev 聊天助手](https://github.com/jev-chat/jev-chat-jarvis) 二次开发，遵循 MIT 协议。原项目 Copyright © 2026 Finderchangchang 与 jev-chat 贡献者。

分发或商用请保留 LICENSE 与 NOTICE，并注明来源。

**免责声明**：本项目只处理你自己设备上、你自己有权查看的聊天。请遵守各聊天软件的许可协议与当地法律法规。
