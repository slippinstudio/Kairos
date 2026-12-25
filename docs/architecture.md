# Kairos 架构

本文记录稳定的系统边界和主要数据流。类型成员、具体 UI 布局和外部接口字段以源码为准。

## 系统概览

Kairos 是 macOS 26+ 的 Apple Silicon 菜单栏应用，由两个进程组成：

- `Kairos`：SwiftUI/AppKit 主应用，负责 UI、网络监控、场景编排、外部网络请求、用户级文件与设置。
- `KairosHelper`：通过 `SMAppService` 注册的 LaunchDaemon，以 Mach service 提供范围固定的特权 DNS 和维护操作。

主应用没有 App Sandbox。需要 root 权限的操作仍必须收敛在 Helper 的固定 XPC 接口内，不能把 Helper 变成通用命令执行器。

## 应用入口与菜单栏界面

`App/KairosApp.swift` 注册应用生命周期和全局菜单命令（`Cmd+,` 直达独立设置窗口，`Cmd+Q` 收起气泡或关闭当前活跃独立窗口），不创建默认主窗口。`App/AppDelegate.swift` 在应用级创建唯一的 `NetworkMonitor`、`SceneStore`、`MihomoViewModel`、`SettingsViewModel` 和 `NetworkToolsViewModel`，分别注入菜单栏 Popover 和 `StandaloneWindowManager`，并启动网络监听、Sparkle、通知和 Helper 健康检查。深度清理的 `NetworkToolsViewModel` 由应用级持有，执行入口拒绝重复请求。

`StatusBarController` 管理 `NSStatusItem`；左键与右键均切换原生 `NSPopover` 的展开与收起，气泡位于图标下方，顶部箭头由系统定位，SwiftUI 背景延伸到原生箭头区域，内容仍遵守安全区。登录项启动时保持收起，手动启动时展开。应用维持 accessory activation policy，不在 Dock 中添加图标；菜单栏底部退出按钮和语言重启终止进程。

`WindowCoordinator` 持有同一个 Popover 和 hosting controller，只承载三个高频一级 Tab（`应用控制`、`DNS 控制`、`网络工具`），内部零二级页切换。点击外部或按 Escape 只收起显示，不销毁视图、不取消后台任务、不丢弃设置草稿；再次打开恢复本次运行期间的选中 Tab。文件选择器、系统确认框和下拉菜单交互期间不会被外部点击监视器误关闭。

`ContentView` 采用原生 `.regularMaterial` 背景与 380×580pt 紧凑布局。顶部 `PopoverNavigationBar` 使用紧凑的原生 `.segmented` 分段栏切换三个 Tab；底部以低高度无外框图标分别提供「设置」（打开独立设置窗口）与「退出」。

`StandaloneWindowManager` 统一管理所有独立窗口：
- **设置窗口（`SettingsWindowController`）**：采用原生 `NSToolbar`（`.preference` 样式），包含 `通用`、`服务`、`数据源`、`系统`、`关于` 5 个 Tab。窗口关闭时如有未保存修改会通过 Sheet 提示保存或放弃。
- **场景编辑窗口（`SceneEditorWindowController`）**：单实例独立窗口，统一通过 `SceneStore` 读写应用控制与 DNS 控制场景，具备未保存草稿的切换与关闭确认保护。
- **网络检测窗口（`NetworkToolWindowController`）**：为 `IP 查询`、`DNS 测试` 和 `IP 质量` 各维护一个可复用的 `.fullSizeContentView` 透明标题栏窗口（仅保留关闭按钮，无默认分割条）。初始态支持 `Esc` 直接关窗，执行态与结果态不响应 `Esc`；DNS 测试与 IP 质量检测进行中整个窗口即为 `DNSProgressBackdrop` 全幅流光进度条，结果态按实测内容高度平滑自适应缩放。

`SceneStore` 是应用控制与 DNS 控制场景的唯一内存事实源，协调 `SceneStorage`、`DNSSceneStorage` 和 `NetworkMonitor`，避免 Popover、场景编辑窗口与设置导入窗口之间出现状态覆盖。`ToastOverlay` 通过 `ToastWindowObserver` 仅在当前活跃窗口渲染，并按 `ToastItem.id` 去重 VoiceOver 播报。

`PopoverContentViewController` 将 SwiftUI 子视图约束在原生安全区内，关闭 hosting controller 的自动尺寸约束和重复安全区传递，外层背景覆盖箭头。`WindowCoordinator` 将内容尺寸与原生安全区分开计算，在气泡挂载后按实际安全区修正外框尺寸，显示器配置变化或菜单栏锚点换屏时重新计算可用宽高。

应用控制与 DNS 控制分别展示「当前网络」概要卡片和单层场景卡片列表，不再嵌套外层卡片；场景卡片圆点标记当前匹配状态。两种场景的独立编辑窗口保留表单校验，保存后沿用既有持久化和网络编排路径。

网络工具分为系统维护（DNS 深度清理）、Mihomo 内核（状态概要与备份/恢复/替换原地操作）和网络检测（点击打开独立窗口）。Mihomo 操作结果通过 `MihomoViewModel.currentOperationResult` 展示最近一次属于当前内核路径的操作反馈。

设置窗口中「通用」包含开机自启与语言，「服务」包含 Mihomo 路径与下载源，「数据源」包含 API Key（标签在上、输入框在下），「系统」包含权限/Helper、日志与配置导入导出，「关于」展示应用图标、版本胶囊、检查更新与版权。导入成功后同步规范化场景至 `SceneStore`。

界面提供 English、简体中文和繁體中文，默认跟随系统。`ApplicationLanguageController` 将用户选择保存在应用 `UserDefaults` 域，并仅在指定语言时写入 `AppleLanguages`；切回跟随系统时删除该覆盖。语言变更通过 `ApplicationRelaunchController` 重启后完整生效，该明确终止意图不会被 Cmd+Q 的隐藏窗口行为拦截。语言偏好不属于 `.kairos` 导入导出格式。

## 代码职责

- `Models/`：`Codable` 业务数据与网络响应模型，不执行 IO。
- `Views/`：页面、组件和用户交互。
- `ViewModels/`：页面状态、取消、进度和异步流程编排。
- `Services/`：系统框架、文件、网络、进程和持久化边界。
- `UseCases/IPQuality/`：IP 质量检测的领域步骤与聚合逻辑。
- `Managers/`：登录项、通知、Toast 等应用级系统服务。
- `Coordinators/`：窗口、退出确认和通知等跨视图流程。
- `Utils/`：日志、校验、超时、文件面板和设计 token。

依赖方向通常为 `View → ViewModel/Coordinator → Service/UseCase → 系统或外部边界`。新增功能应沿用这一方向，不让 View 直接承载复杂 IO，也不让底层 Service 依赖具体页面。

普通数据输入保留原生文本编辑控件，统一使用 36pt 高的圆角外框及系统语义颜色，聚焦与校验失败时显示相应边框。相邻操作按钮高 28pt，与输入框间隔 8pt、垂直居中。查询、测试、清空和密码显隐操作位于输入框旁。设置页的路径使用可编辑输入框；设置输入框均提供清空按钮，API Key 的显示切换位于输入框后，帮助入口位于标题旁。

## 网络场景

`NetworkMonitor` 使用 `NWPathMonitor` 监听路径变化，是网络自动化的应用级编排器。路径变化后，它在后台通过 `RouterInfoService` 读取本地网关 IP 和活跃接口，并经 `DNSManager` 请求 root Helper 读取当前默认网关及其 MAC。Helper 自行选择网关和主接口，仅匹配该接口的 ARP 记录，不接受客户端指定地址。主应用不能假定普通进程能读取 ARP 表；Helper 不可用时仍显示本地网关 IP，MAC 显示为不可用并记录原因。Helper 安装、修复或状态变化后会重新获取网络信息；旧的异步刷新结果不会覆盖较新的网络状态。随后在主线程更新状态并运行两套匹配引擎。

应用控制链路：

1. `SceneMatchingEngine` 按启用状态、网关 IP 和 MAC 精确匹配场景。
2. 新选择的应用保存完整路径，界面显示短名称；旧名称和 Bundle ID 引用继续兼容。`AppControlService` 先解析目标应用的 Bundle ID 与位置，再通过精确身份检查、启动和退出；退出其他应用需要辅助功能权限。退出请求发送成功不代表已经退出，只有确认目标进程终止后才记录为由 Kairos 关闭。等待超时只结束当前等待，仍保留已发送请求的进程观察；稍后退出的回执进入同一恢复记录，并按最新场景处理。
3. 离开场景后，只恢复不再受当前场景控制、且此前由 Kairos 确认关闭的应用。原本没有运行或退出失败的应用不进入恢复集合；恢复失败保留记录，按已有次数限制重试。异步执行期间网络或配置发生变化时，停止旧决策并处理最新匹配。

DNS 链路：

1. `DNSSceneMatchingEngine` 使用相同的网关 IP + MAC 规则选出第一个启用场景。
2. 当前匹配结果与已成功应用的配置分别维护；编辑 DNS 内容或接口变化会重新判断是否需要应用，不只比较场景 ID。
3. 活动接口使用 BSD 名称（如 `en0`）定位并去重，不使用可变化或重复的显示名称。Helper 只在当前网络位置的已启用服务中精确匹配 BSD 名称，不接受显示名称；没有匹配或存在多个匹配时明确报错。`DNSManager` 经 XPC 请求 Helper 设置当前活动接口的 DNS，只有操作成功才记录已应用状态；失败明确报告，并允许后续刷新重试。网络刷新开始、停止监控或规则变化使旧写入计划失效，每个尚未发送的接口请求前检查计划版本；已发送操作继续接收回执，不在刷新期间使用旧网关启动新计划。
4. 没有匹配场景时清除匹配指示，保持现有 DNS，不把 DNS 场景当作代理 profile。系统 DNS 配置变化会刷新应用级概览缓存。

## 特权 Helper 与 XPC

`DNSManager` 负责 Helper 注册、系统批准状态、版本和 bundle 指纹健康检查、必要时重新注册，以及带超时的 XPC 调用。`KairosHelper/main.swift` 建立 privileged Mach listener，并使用双方当前签名的 Team ID 和 bundle identifier 生成 reciprocal code-signing requirement；无法建立可信要求时拒绝连接或监听。

XPC 契约在以下文件各保留一份：

- `App/Services/DNSHelperProtocol.swift`
- `KairosHelper/DNSHelperProtocol.swift`

两份 selector、参数和返回类型必须同步。Helper 通过 `SystemConfiguration` 设置 DNS 和刷新接口；对于无公开 API 的操作，只执行代码中固定绝对路径的 DNS cache、ARP 和 `purge` 命令。不得接受任意命令、参数拼接或不受限文件路径。

Helper 由 Kairos 自行注册和升级，不属于 Sparkle 的运行时控制范围。修改 target 嵌入方式、LaunchDaemon plist、entitlements、bundle identifier 或签名逻辑时，必须把 app 与 Helper 作为一个发布契约验证。

## 网络工具与外部服务

- IP 查询：`IPQueryViewModel → IPQueryService → ipapi.is`。使用设置中已保存的 ipapi.is Key；未配置时采用匿名精简响应。服务边界分别解析匿名扁平格式和完整嵌套格式，再转换为查询结果；缺失项显示“—”，缺少完整坐标时不显示地图，不从使用地推断 ASN 注册地或 IP 类型。接口能力及额度以 [ipapi.is 官方文档](https://ipapi.is/developers.html) 为准。
- IP 质量：`IPQualityViewModel` 调度 `UseCases/IPQuality/`，并由 `IPDataSourceService` 并行访问可用的数据提供方。IP 类型在运行时保留独立于展示译文的分类，按来源优先级选取第一个有效分类；对比数据的持久化字段语义保持不变。ipapi.is 的 VPN 字段按服务商真值契约解析，缺失或 null 保留未知，评分与风险因子共用同一解析结果；本地合成评分遵守 0–100 范围。各来源已返回的基础资料在同一次请求中保留并聚合，风险因子包含所有已支持且提供该信息的来源，不为填补字段重复请求。来源请求失败在结果页列出具体错误，全部失败则终止检测；流媒体检测的网络、解析与超时错误向上传递，不伪装成未解锁。IPinfo 按已配置 Token 选择官方接口，未配置时选择 widget，不在接口失败后自动改用另一接口。IPWHOIS 未配置 Key 时使用 `https://ipwho.is/{ip}`，配置后使用[官方 Pro 接口](https://ipwhois.io/documentation/pro) `https://ipwhois.pro/{ip}?key=…`；凭据作为独立查询参数编码。
- ipapi.is 的 IP 查询与质量检测共享按请求身份区分的限流状态，429 后遵守服务商的 `Retry-After`；若未提供有效恢复时间，则回退 10 分钟冷却并在等待期间明确报错（不再编造 UTC 午夜恢复时间）。同一来源限流不阻断其他来源。
- DNS 基准：`DNSBenchmarkService` actor 直接向用户选择的 resolver 发送 UDP/53 A 记录查询。IP 质量使用的域名解析支持取消和截止时间，超时显式报告，不用阻塞解析包装成假超时。
- 深度清理：`NetworkMaintenanceService` 会短暂断开并恢复 Wi-Fi，经 Helper 清 DNS/ARP、刷新接口和执行 `purge`，同时直接清除 Chrome/Firefox cache。该功能会中断网络并删除用户浏览器缓存，只能由明确的用户操作触发。

`App/Info.plist` 已移除 `NSAllowsArbitraryLoads`，外部请求遵守系统 ATS 安全传输要求（仅 HTTPS，并在系统边界验证 URL、状态码和响应数据）。

## Mihomo 内核维护

`MihomoViewModel` 聚合配置、文件、下载和关联应用进程服务。该模块不运行 Mihomo，也不管理代理规则。

- `MihomoConfigService` 保存内核路径、关联应用、GitHub Releases URL 和 asset 文件名前缀。
- `MihomoProcessService` 检查全部关联应用实例、逐个请求退出，确认全部终止后才放行内核维护；拒绝退出或超时明确报错。
- `MihomoDownloadService` 查询用户配置仓库的最新 prerelease，下载匹配的 `.gz`，按实际接收字节报告进度；总大小未知时显示不定进度。要求 asset 提供 SHA-256 digest 并校验压缩包。随后由系统 zlib 分块解压完整 gzip，校验 CRC32 和解压长度；不使用固定大小的输出缓冲区，不将截断或校验失败的数据交给内核替换流程。
- `MihomoFileService` 对现有内核创建 `.bak`，再暂存并原子替换或恢复。
- 等待关联应用退出时，回调注册、取消与完成使用同一同步状态；先取消后注册仍能结束等待，观察者与回调在锁外清理。

文件服务只接受用户 home 下的普通文件，拒绝 symlink、`.app` bundle 内路径和不可写位置，并验证替换文件是 arm64 Mach-O。GitHub asset 缺少 digest 或校验不一致时拒绝继续安装。

## 持久化与导入导出

- 应用场景：`~/Library/Application Support/Kairos/scenes.json`。
- DNS 场景：`~/Library/Application Support/Kairos/dnsScenes.json`。
- 日志：`~/Library/Application Support/Kairos/Logs/`（目录 `0700`、日志文件 `0600`），文件名按日期切分并在跨日写入时自动滚动到新日志文件；单文件上限 10 MiB，初始化及跨日切换时清理超过 7 天的日志。最低记录等级默认 Info，用户选择会持久化；日志时间在调用点同步捕获，并在写入前对 URL 中的敏感查询参数和 DB-IP 密钥路径做脱敏。应用退出时同步刷新并关闭写入句柄。
- API Key：`~/Library/Application Support/Kairos/credentials.json`（目录 `0700`、文件 `0600`），提供从旧版 `UserDefaults` 的一次性迁移（仅在新文件写入成功后删除旧键）；Mihomo 配置仍保存在 `UserDefaults`。
- `.kairos` 设置文件：JSON envelope，当前格式版本为 2，包含两类场景、Mihomo 配置及可选的 API Key（默认不导出 API Key，以 `includesAPIKeys: false` 与空密钥结构兼容既有格式；勾选包含 API Key 导出时以 `0600` 权限写入）。

场景存储使用原子写入，并可从旧版 `UserDefaults` 迁移；新文件写入成功后才能删除迁移源。只有文件不存在表示初始空数据，读取、解码和写入失败都向调用方报告，不将错误转换为空场景或成功状态。

Mihomo 配置只有在偏好项确实不存在时采用默认值；存在但类型错误或解码失败时报告原错误，设置保存、维护操作和导出不能用默认配置覆盖它；API Key 保存与失败的 Mihomo 配置加载解耦，不阻止独立保存凭据，修复 Mihomo 配置后可重新加载。

设置导入先解析并验证版本、必需字段、场景身份唯一性及与编辑器一致的场景字段规则，再经用户确认提交；当导入文件 `includesAPIKeys == false` 时保留本机现有 API Key。无效网关、DNS 或应用项在任何文件写入前被拒绝，并报告场景及字段位置。提交前根据本机的 Mihomo 应用路径重新读取 Bundle ID 和名称，不信任导出机器的身份信息；路径无效时拒绝全部写入，空路径表示解除关联。仅版本 1 保留已定义的 Mihomo 缺省兼容，版本 2 缺少配置即报错，未知未来版本拒绝导入。场景文件、Mihomo 配置或凭据写入失败时恢复原状态，恢复失败同样明确报告；持久化成功后才更新运行态和成功提示。导出遇到读取错误也直接失败。如导出包含 API Key 的设置文件，仍应视为敏感文件。

## 更新与分发

`ApplicationUpdateController` 包装 Sparkle 2，根据构建注入的 stable、beta 或 alpha 通道决定允许的更新。appcast URL、EdDSA 公钥、签名 feed 和解压前验证开关位于 `App/Info.plist`。发布流水线、版本清单与 Homebrew/Appcast 更新见 `docs/development.md`。

## 当前已知风险与限制

- 手动勾选「导出时包含 API Key」生成的 `.kairos` 文件仍为明文 JSON（写入权限已收紧为 `0600`），仍需妥善保管。
- XPC 协议由两个 target 重复维护，缺少自动一致性检查。

修复这些问题时应修改根因和契约，并为失败路径补充可执行验证；在修复落地前，文档和 UI 不应声称已经提供相应保障。
