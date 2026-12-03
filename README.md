# MailHub（邮箱助手）

对标心蓝邮箱批量登录查件管理助手的 iOS 版本。SwiftUI + Network.framework 实现，无第三方依赖，通过 GitHub Actions 云端编译出 IPA，用巨魔（TrollStore）安装到 iOS 16.0.2。

## 功能

- 多邮箱账号管理（IMAP/POP3 字段、密码存 Keychain）
- **验证码提取**（核心功能）：每个邮箱点「解析」，自动拉取最近邮件并提取验证码，点击结果卡片一键复制；也支持「批量解析全部验证码」
- 批量连通性检测（受控并发，状态标记）
- 拉取 INBOX 邮件头（UID / 发件人 / 收件人 / 主题 / 日期 / 大小）
- 关键词搜索、导出 CSV 清单
- **TXT 文件批量导入**：自动识别邮箱/密码、推断 IMAP 服务器、去重、兼容 UTF-8/GBK
- 运行日志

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
5. 提取规则：优先匹配「验证码 / 校验码 / 动态码 / verification code / OTP」等关键词附近的 4-10 位数字或字母数字串，兜底扫描正文独立数字；自动排除年份误判。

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
- 换 token 依次尝试 `login.microsoftonline.com/consumers/oauth2/v2.0/token`（带 IMAP scope）与 `login.live.com/oauth20_token.srf`（旧端点），成功后内存缓存 50 分钟
- 若日志显示笼统的 `The operation couldn't be completed (Network...)`：请升级到新版本后看具体阶段——`换取 access_token 失败` 表示手机到微软令牌端点不通；`连接 IMAP 服务器失败` 表示到 `outlook.office365.com:993` 不通；两者通常换 Wi-Fi/蜂窝网络即可排除本地网络限制。
- 重新导入同一账号会**更新**其 client_id/refresh_token（旧版导入缺 client_id 的账号，重导一次即可修复）
- 第三段若形如 `imap.xxx.com` 则作为自定义 IMAP 主机
- 根据域名推断主机：hotmail/outlook/live → `outlook.office365.com:993`，QQ/163/Gmail/新浪/iCloud 等同理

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
