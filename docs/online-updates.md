# macOS 在线更新

发行版启动后会自动检查更新，也可在菜单栏面板的「⋯」菜单选择「检查更新…」。发现新版本时由用户确认安装。首个带 Sparkle 的版本通过 DMG 手动安装。从该版本开始，Sparkle 会优先尝试与当前版本匹配的差分包，完整 ZIP 用于其他版本及差分失败时回退。[Sparkle 差分更新](https://sparkle-project.org/documentation/delta-updates/)

## 构建与生成更新包

发行构建继续使用 Developer ID 和 Apple 公证，应用和数据目录沿用原有标识。`VERSION` 同时写入显示版本和 `CFBundleVersion`，每次发布使用递增的版本号。应用固定使用 Sparkle 2.10.1 和 AgentMeter 专用 Ed25519 公钥。对应的私钥保存在发布 Mac 的钥匙串，Sparkle 账户名为 `local.agent-meter.menubar.release`。[Sparkle 发行包](https://github.com/sparkle-project/Sparkle/releases/tag/2.10.1)

在发布 Mac 上指定现有 `notarytool` 钥匙串配置。App 和 DMG 构建脚本也兼容原有 Apple 凭据环境变量。

```sh
version="$(cat VERSION)"
app="$PWD/release/$version/Agent 用量.app"
candidate="$PWD/release/$version/candidate"
export AGENT_METER_NOTARY_PROFILE=AgentMeter
export SPARKLE_BIN_DIR=/path/to/sparkle/bin

SIGN_MODE=dist AGENT_METER_APP_OUTPUT="$app" sh menubar/scripts/build-app.sh
python3 scripts/update_release.py prepare "$app" "$candidate" \
  'release/第一份历史 ZIP' 'release/第二份历史 App'
```

`prepare` 使用已经构建并验收的同一份 App，生成 GitHub DMG、更新清单、完整 ZIP、适用的差分和两份校验清单。它校验 App 签名与公证票据，并只读挂载 DMG，核对其中的 App 与更新 ZIP 逐文件一致。候选目录通过校验后才出现，之后可以用 `verify-prepared "$candidate"` 重查，发布重试时继续使用原候选目录。

首次发布时省略历史包参数。后续传入一个或多个旧版的原始签名 App 或正式 ZIP。脚本实际应用每份差分，并核对应用后的文件、权限、符号链接和代码签名。与完整 ZIP 一样大或更大的差分会单独略过，其他基线仍可生成差分。使用原始发布 ZIP 作为基线可以让差分对应到用户已安装的版本。

本地演练可传入 `prepare --dry-run`，使用带 Sparkle 配置的独立测试 App 和旧版基线。演练会实际生成和重放差分并挂载 DMG，输出使用本机地址的未签名清单。重复验证时传入 `verify-prepared --dry-run`。需要在客户端尝试安装时，开发构建可显式配置 `AGENT_METER_UPDATE_PUBLIC_KEY_FILE` 和独立的 `AGENT_METER_UPDATE_FEED_URL=http://127.0.0.1:端口/agentmeter/appcast.xml`，再用该测试公钥对应的私钥签名更新包。

## 发布并回下载验证

公网清单路径是 `https://update.joycine.xyz/agentmeter/appcast.xml`。它沿用 JoyCineBox 的 Cloudflare Tunnel 和 5.27 源站，AgentMeter 包放在 `/home/Guan/joycinebox-updates/public/agentmeter`。首次配置时，将 [Caddy 路由](../scripts/update-server/Caddyfile) 合入源站配置，并使该清单绕过 CDN 缓存。清单返回 `Cache-Control: no-store`，带版本号的包可缓存。

在同版本的 GitHub Release 上传候选目录根部的 DMG 和 `SHA256SUMS`。公开发布后可独立核对这两个文件，再同步 Sparkle 更新源。

```sh
python3 scripts/update_release.py verify-published "$candidate" --github Gary23333/agent-meter
sh scripts/deploy-update.sh "$candidate/update"
python3 scripts/update_release.py verify-published "$candidate" --appcast
```

更新源先校验签名、校验和及 App 公证，再上传版本包并原子切换清单。`verify-published` 将各地址的公开下载文件与本地候选逐字节核对，可分别重试 GitHub 和 appcast。发布后，在旧版独立副本中检查更新，确认 `.delta` 下载、安装和重启，再用未提供差分的旧版验证完整 ZIP 路径。
