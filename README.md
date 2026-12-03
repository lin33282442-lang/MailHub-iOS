# MailHub（邮箱助手）

对标心蓝邮箱批量登录查件管理助手的 iOS 版本。SwiftUI + Network.framework 实现，无第三方依赖，通过 GitHub Actions 云端编译出 IPA，用巨魔（TrollStore）安装到 iOS 16.0.2。

## 功能

- **翻页「注册资料」**（当前主界面，对齐 PC 端「注册资料表格生成工具」）：一次多选导入 3 类 TXT/XLSX，一次显示一个店铺，左右滑动或点「上一页 / 下一页」翻页；字段含 **姓名 / 店铺名 / 邮箱 / 邮箱密码 / 邮编 / 电话**，以及 **邮箱验证码 + 手机验证码**；所有字段点击即复制
- **手动取码**：每张卡片下方两个框各有按钮——**「取邮箱码」/「取手机码」**，点一次取一次，点码本身即复制；**不做任何自动轮询**（避免限流和误取旧码）
- 多邮箱账号管理（IMAP/POP3 字段、密码存 Keychain）
- **验证码提取**（核心功能）：每个邮箱点「解析」，自动拉取最近邮件并提取验证码，点击结果卡片一键复制；也支持「批量解析全部验证码」
- **双通道取信**：优先 IMAP 993（收件箱+垃圾箱），端口被网络封锁时自动切换 HTTPS 443（Microsoft Graph / Outlook REST），解决手机上常见的 `NWError 0` / `连接已断开`
- 批量连通性检测（受控并发，状态标记）
- 拉取 INBOX 邮件头（UID / 发件人 / 收件人 / 主题 / 日期 / 大小）
- 关键词搜索、导出 CSV 清单
- **TXT 文件批量导入**：自动识别邮箱/密码、推断 IMAP 服务器、去重、兼容 UTF-8/GBK
- 运行日志

## 注册资料翻页：文件与生成规则

在首页点「选择资料文件（可多选，自动识别）」，一次选中下面 3 个文件即可，导入后自动生成资料卡片。文件内容自动分类，不依赖文件名：

| 文件 | 格式 | 识别依据 | 示例 |
|---|---|---|---|
| 邮箱账号 | `邮箱----密码----client_id----refresh_token`（也支持 XLSX） | 含 `@` 且含 `----` | `测试-有效令牌.txt` / `历史邮箱.xlsx` |
| 接码链接 | `手机号----https://...` | 含 `http` | `测试接码.txt` |
| 邮编库 | 每行一个 5 位邮编 | 每行都是 5 位数字 | `美国邮编.txt` |

生成规则复刻自参考工具：

- **姓名**：取邮箱 `@` 前部分 → 去掉尾部数字 → 按 `[._\-+]` 切段 → **在每个大写字母处分割**（`([A-Z]+)([A-Z][a-z])`、`([a-z])([A-Z])`）→ 每词首字母大写 → **一行显示（各段用空格连接，如 `Loduca Bran`）**，**整块点击一次复制完整姓名**。例：`AvellarTraves137@hotmail.com` → 两行 `Avellar` / `Traves`；**全小写前缀没有大写切分点时按 6:4 兜底拆两段**，例：`loducabran6206@hotmail.com` → `Loduca` / `Bran`（旧数据无需重新生成，展示时自动拆）
- **页码与标题**：卡片头 `#编号 + 邮箱`（邮箱点击即复制），姓名单独分行展示
- **店铺名**：邮箱前缀去掉非字母数字取前 8 位 + 2 个随机小写字母 + 2 位随机数字。例：`AvellarT` + `ei` + `26` → `AvellarTei26`（随机部分每次不同，重新生成时保留已生成的名字）
- **配对**：邮箱按序 ↔ 接码按序；邮编从库里随机不重复分配；接码不足的店铺电话留空
- **邮箱验证码**：走已验证的 Microsoft Graph 通道拉最近邮件提取（`graph.microsoft.com/.default` scope）
- **手机验证码**：GET 接码链接拿纯文本短信，同样只认 4/6 位；无短信时显示「暂无短信」
- 所有字段（含两个验证码）**点击即复制**，已复制到剪贴板会短暂显示勾；批量提取并发上限 4，避免限流
- **取码按钮**：`取邮箱码` 走 Graph 拉最近 15 封邮件提取；`取手机码` GET 接码链接。加载中按钮显示转圈，结果分别为 `未收到` / `暂无短信` / `失败`
- **搜索框**：顶部放大镜输入框（无提示文字）可搜 姓名 / 邮箱 / 店名 / 电话 / 邮编 / 编号（`#3` 或 `3`），结果列表点一下直接跳到那一页
- 卡片按屏幕可用高度铺满（行距更松）；姓名一行显示，点击复制带空格的完整姓名

## 仓库与编译状态

- 仓库：`https://github.com/lin33282442-lang/MailHub-iOS`（私有）
- 工作流：`.github/workflows/build-ipa.yml`（Build MailHub IPA）
- 触发方式：push 到 main，或在 Actions 页面点 **Run workflow**
- 编译配置参考 RemoteCast 实测：使用 `macos-15-intel` runner（ARM 池易被取消），`ldid` ad-hoc 签名，无需 Apple Developer 账号
- 编译完成后在 Artifacts 下载 `MailHub-TrollStore`（zip 包，内含 `MailHub.ipa`）

## 编译（无需 Mac）

1. 打开仓库 → Actions 标签 → 找到 **Build MailHub IPA** → 点 **Run workflow**。
2. 等待约 3–6 分钟，运行完成后在 Artifacts 下载 `MailHub-TrollStore`。
3. 解压得到 `MailHub.ipa`。

## 安装到 iOS 16.0.2（巨魔）

前置：设备已安装 TrollStore（iOS 16.0.2 在支持区间内）。

方式一（推荐）：
1. 把 `MailHub.ipa` 通过 AirDrop / 数据线传到手机的「文件」App。
2. 在文件 App 里长按 IPA → 分享 → 选择 **TrollStore**。
3. TrollStore 会提示安装，确认后等待完成。
4. 桌面出现「邮箱助手」图标，打开即可。

方式二（URL Scheme，需把 IPA 传到可访问的网络地址）：
```
apple-magnifier://install?url=https://你的地址/MailHub.ipa
```

## 使用（验证码提取）

1. 账号页 →「从 TXT / XLSX 导入账号」批量添加邮箱（也可手动添加）。
2. 每个邮箱行点「**解析**」→ App 连接该邮箱，扫描最近 15 封邮件，提取验证码显示在卡片上。
3. 点击验证码卡片 → 自动复制到剪贴板，直接粘贴使用。
4. 想一次提取所有邮箱：点「**批量解析全部验证码**」（并发 5 个）。
5. 提取规则：**只认 6 位或 4 位数字**（5 位邮编、7~8 位订单号一律不认）；优先关键词（code / verification code / 验证码…）后紧跟的数字，其次独占一行的数字，最后才在标题含关键词时全文兜底；自动排除地址类上下文（Redmond / One Microsoft Way / ZIP）与 4 位年份，找不到就显示「未收到」，绝不给错码。

## 使用（账号管理）

1. 打开 App → 账号页 → 点「添加邮箱账号」手动添加，或点「从 TXT / XLSX 导入账号」批量导入。
   - IMAP 常用主机：163 为 `imap.163.com`、QQ 为 `imap.qq.com`、Gmail 为 `imap.gmail.com`。
   - 密码填**授权码**（多数邮箱需在网页设置里开启 IMAP 并生成授权码）。
2. 点「批量检测全部账号」验证账号连通性。
3. 切到邮件页，点「同步邮件」拉取最近 50 封。
4. 设置页可导出 CSV、查看日志。

### TXT 导入格式

**两种导入入口**：
- App 内：账号页 →「从 TXT / XLSX 导入账号」→ 文件选择器选文件
- 系统外：在「文件」App 里长按 TXT/XLSX → 分享 → 选「邮箱助手」，直接传进来

支持 `.txt` 和 `.xlsx`（真实验证：`历史邮箱.xlsx`，3500 行，A 列整行 `邮箱----密码----UUID----令牌`）。xlsx 内置轻量 ZIP+XML 解析器，无第三方依赖。TXT 每行一个账号。

**主格式（4 段，`----` 分隔）**：

```
邮箱----密码----client_id----refresh_token
```

真实样例：
```
McnabbSolymani596@hotmail.com----lqnxuvz4125----9e5f94bc-e8a4-4e73-b8be-63364c29d753----M.C508_BAY.0.U.MsaArtifacts...
```

解析规则：
- 第 1 段：邮箱地址；第 2 段：密码（微软 IMAP 实际不用）
- 第 3 段：UUID 格式的 **client_id**（OAuth 应用 ID）
- 第 4 段：**refresh_token**（`M.C508_BAY...` / `M.R3_BAY...` 开头，长期有效）
- **认证流程**：先用 client_id + refresh_token 向微软端点换取短期 `access_token`，再用后者走 **XOAUTH2** 登录 IMAP。refresh_token 不能直接当 access_token 用（那样会认证失败）
- 换 token 采用**端点 × scope 双循环**（对齐 PC 端「注册表格生成工具」）：
  - 端点：`consumers/oauth2/v2.0/token` → `common/oauth2/v2.0/token` → 旧 `login.live.com/oauth20_token.srf`
  - IMAP 通道 scope：`outlook.office.com/IMAP.AccessAsUser.All offline_access` → `outlook.office.com/.default offline_access`
  - HTTPS 通道 scope（真实账号实测确定）：`graph.microsoft.com/.default offline_access` → `outlook.office.com/.default offline_access` → `IMAP.AccessAsUser.All` → 不传 scope（继承权限）→ 旧 Live 端点
  - **token 的 audience 必须与接口配对**：`graph.microsoft.com/.default` 换出的 token 只能打 Graph；`outlook.office.com` / 无 scope 换出的 token 只能打 Outlook REST v2.0。混用会稳定返回 `401 InvalidAuthenticationToken`。裸 `Mail.Read` 在该 client_id 上会 `AADSTS70000` 失败，已移除
  - 成功后内存缓存 50 分钟
- **refresh_token 轮换**：v2.0 端点每次刷新会返回新的 refresh_token，App 会自动写回 Keychain，避免第二次解析全部失效
- **IMAP 主机双回退**：`outlook.office365.com` ↔ `imap-mail.outlook.com`
- **双通道取信**（关键）：IMAP 993 连接失败或超时（8 秒）时，自动改用 HTTPS 443 的 Microsoft Graph 拉邮件（Outlook REST v2.0 兜底），扫描 `/me/messages`、`junkemail`、`inbox` 三个列表并取正文。日志会显示 `走 Microsoft Graph 通道（HTTPS 443）`。Graph 主通道与 Outlook REST 兜底均在真实 Hotmail 账号上验证过 HTTP 200；Outlook REST 不支持 `$orderby`，故只带 `$top`
- 一旦检测到 993 不通会自动切「HTTPS 优先」模式，后续账号不再等待超时；也可在设置页手动开启「强制使用 HTTPS 443 通道」
- 若日志出现 `NWError error 0` 或 `连接已断开`：说明 993 端口被当前网络（WiFi / 运营商 / 越狱网络配置）拦截，属网络层问题，不是账号或代码问题；App 会自动走 443 兜底
- **收件箱 + 垃圾箱**都会扫描（验证码邮件常被投递到垃圾箱）；正文解码已修正 CRLF 换行与 `BODY.PEEK[]` 响应
- **验证码规则**：HTML 先规范化（块级标签换行、其余标签换空格），再去页脚（版权/退订/微软地址），只认 6/4 位数字，支持 `1 2 3 4 5 6` 空格分隔写法，排除地址类上下文、年份、全相同数字；标题无关键词时不做全文猜测，宁可返回「未收到」
- 重新导入同一账号会**更新**其 client_id/refresh_token（旧版导入缺 client_id 的账号，重导一次即可修复）
- 第三段若形如 `imap.xxx.com` 则作为自定义 IMAP 主机
- 根据域名推断主机：hotmail/outlook/live → `imap-mail.outlook.com:993`（自动回退 `outlook.office365.com`），QQ/163/Gmail/新浪/iCloud 等同理

**兼容格式**：`email:password`、`email,password`、`email;password`、`email|password`、`email password`、`email----password`

其他规则：
- 自动跳过空行、`#` / `//` 注释行、CSV 表头；按邮箱去重
- 导入前弹预览页（显示识别数量、OAuth 令牌数量）
- **逐个导入**：预览列表每行点 ＋ 号导入一个，导入后从待导入列表消失；也可点「导入全部剩余」一次性完成
- 密码与令牌均打包存入 Keychain（整包写入，3500 账号不卡顿），不写入普通文件
- 批量检测采用受控并发（最多 8 个同时连接），避免 3500 账号打爆网络
- 文本编码：优先 UTF-8，自动回退 GB18030/GBK

## 注意事项

- 仅用于管理你自己拥有或已获授权的邮箱账号。
- 遵守邮箱服务商的速率限制与服务条款；不要用于无差别群发或垃圾邮件。
- 密码通过 Keychain 存储，不写入普通文件。
- POP3 字段已预留，当前收发逻辑基于 IMAP。
